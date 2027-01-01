import SwiftUI

struct OptimizePanel: View {
    @ObservedObject var h: Hub
    @ObservedObject var disk: CleanupStore
    @ObservedObject var programs: ProgramList
    @ObservedObject var coach: ConnectionCoach
    var busy: Bool { disk.scanning || programs.checking || coach.looking || h.loading }
    func inspect() {
        guard !testing else { return }
        h.optimizationDate = Date()
        h.update(true)
        if disk.audit == nil && disk.selected.isEmpty && disk.root == nil { disk.start() }
        programs.refresh()
        coach.examine()
    }
    var bar: some View {
        HStack(spacing: 16) {
            Act("Оптимизировать Mac", "wand.and.stars", true) {
                h.openExtra(.optimize)
                if h.optimizationDate == nil { inspect() }
            }.disabled(disk.moving || programs.moving).accessibilityIdentifier("optimize")
            Hint(
                h.optimizationDate == nil
                    ? "Нагрузка, приложения, сеть и проверка диска с поиском копий. Удаление только по подтверждению."
                    : (busy
                        ? "Проверка идёт. Откройте промежуточные результаты."
                        : "Открыть рекомендации и перейти к действиям."))
        }.padding(13).frame(maxWidth: .infinity, alignment: .leading).background(
            Color.surface, in: .rect(cornerRadius: 14))
    }
    func line(_ title: String, _ description: String, _ icon: String, _ action: String, perform: @escaping () -> Void)
        -> some View
    {
        HStack(spacing: 16) {
            RowInfo(title, description, "", icon)
            Spacer()
            Act(action, "chevron.right", action == "Очистка", action: perform)
        }
    }
    var body: some View {
        Paper("Оптимизировать Mac", "wand.and.stars") {
            HStack {
                Button {
                    h.extra = nil
                } label: {
                    Label("К обзору", systemImage: "arrow.left")
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Act(h.optimizationDate == nil ? "Начать проверку" : "Повторить диагностику", "magnifyingglass", true) {
                    inspect()
                }.disabled(busy || disk.moving || programs.moving || coach.measuring)
            }
            Hint(
                "Проверим нагрузку, расход энергии, программы и локальную сеть. Если нет готовой проверки хранилища, включим обход внутренних дисков со сравнением содержимого файлов одинакового размера. Решение о каждом действии остаётся за вами."
            )
            if let date = h.optimizationDate {
                Divider()
                Status((busy ? "Проверка идёт • " : "Проверка запущена • ") + stamp(date, "HH:mm:ss"), !busy)
                if disk.scanning {
                    RowInfo(disk.activity.step, disk.activity.count.formatted() + " объектов", "", "internaldrive")
                    Button("Остановить проверку хранилища") { disk.cancel() }
                } else if let audit = disk.audit, let smart = audit.sections[.smart] {
                    let selected = smart.filter { $0.group?.automatic == true }
                    line(
                        "Кэш и архивные журналы • " + bytes(selected.reduce(0) { $0 + $1.size }),
                        "Рекомендовано файлов • \(selected.count). Проверка диска • " + stamp(audit.checkedOn)
                            + ". В «Хранилище» можно обновить результаты.", "externaldrive", "Очистка"
                    ) {
                        disk.kind = .smart; h.page = .files
                    }
                    let copies = audit.sections[.twins] ?? []
                    line(
                        "Точные копии • \(copies.count)",
                        "Размер копий • " + bytes(copies.reduce(0) { $0 + $1.size }) + ". Сверьте пути и теги.",
                        "doc.on.doc", "Сравнить"
                    ) {
                        disk.kind = .twins; h.page = .files
                    }
                } else {
                    line(
                        "Хранилище", "Для продолжения откройте общую проверку. Текущий выбор сохранён.",
                        "internaldrive", "Проверить"
                    ) { h.page = .files }
                }
                ListLine()
                let old = programs.entries.filter { $0.isOld && !$0.protected }
                line(
                    programs.checking ? "Проверяем программы…" : "Не запускались больше 90 дней • \(old.count)",
                    old.isEmpty
                        ? "Учитываются только программы с известной датой запуска."
                        : old.prefix(4).map(\.name).joined(separator: ", "), "app.badge", "Программы"
                ) { h.openExtra(.apps) }
                ListLine()
                let tasks = h.live.tasks.filter { $0.cpu >= 20 && $0.id != Int(getpid()) }
                line(
                    "Процессы с CPU от 20 % • \(tasks.count)",
                    tasks.isEmpty
                        ? "Сейчас превышений нет."
                        : tasks.prefix(4).map { $0.name + " " + num($0.cpu) + " %" }.joined(separator: "   •   "),
                    "cpu", "Нагрузка"
                ) { h.page = .load }
                ListLine()
                let energy = h.power.instant.prefix(3)
                line(
                    "Текущая мощность приложений",
                    energy.isEmpty
                        ? "Нужно два последовательных замера."
                        : energy.map { $0.name + " " + num($0.mW(h.power.span), 0) + " мВт" }.joined(
                            separator: "   •   "), "battery.75percent", "Расход"
                ) { h.page = .energy }
                ListLine()
                let connection =
                    coach.check?.advice(connected: h.netOK, viaWifi: h.net == "Wi-Fi") ?? "Оцениваем нагрузку на сеть…"
                line("Соединение", connection, "wifi", "Интернет") { h.page = .network }
            }
        }
    }
}
