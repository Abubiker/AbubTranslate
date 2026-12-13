import AppKit
import Carbon.HIToolbox

/// Глобальные хоткеи через Carbon RegisterEventHotKey.
/// Виртуальные коды клавиш → не зависят от раскладки;
/// Caps Lock не входит в модификаторы и на хоткей не влияет.
final class HotKeyManager: @unchecked Sendable {
    enum Slot: Int, CaseIterable {
        case translate
        case speak
        case ocr
    }

    var onKeyDown: ((Slot) -> Void)?

    private var hotKeyRefs: [Slot: EventHotKeyRef] = [:]
    private var registeredCombos: [Slot: (keyCode: UInt32, modifiers: UInt32)] = [:]
    private var eventHandler: EventHandlerRef?
    private let lock = NSLock()

    init() {}

    deinit {
        // Снять все хоткеи и хендлер — иначе останется passUnretained указатель на мёртвый объект
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandler {
            RemoveEventHandler(handler)
        }
    }

    /// `false` — комбинация занята другим приложением либо системой.
    /// Возвращать статус обязательно: молчаливый провал регистрации выглядит
    /// как «хоткей просто не работает» и не поддаётся диагностике.
    @discardableResult
    func register(slot: Slot, keyCode: UInt32, modifiers: UInt32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        // Carbon регистрирует один комбо под разными ID без ошибки — оба
        // хендлера потом сработают на одно нажатие. Проверяем сами.
        for (otherSlot, combo) in registeredCombos where otherSlot != slot {
            if combo.keyCode == keyCode, combo.modifiers == modifiers {
                return false
            }
        }
        installEventHandlerIfNeeded()
        let previous = registeredCombos[slot]
        unregisterLocked(slot: slot)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            EventHotKeyID(signature: OSType(0x41425452), id: UInt32(slot.rawValue) + 1),
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else {
            if let previous {
                var restoredRef: EventHotKeyRef?
                let restoreStatus = RegisterEventHotKey(
                    previous.keyCode,
                    previous.modifiers,
                    EventHotKeyID(signature: OSType(0x41425452), id: UInt32(slot.rawValue) + 1),
                    GetApplicationEventTarget(),
                    0,
                    &restoredRef
                )
                if restoreStatus == noErr, let restoredRef {
                    hotKeyRefs[slot] = restoredRef
                    registeredCombos[slot] = previous
                }
            }
            return false
        }
        hotKeyRefs[slot] = ref
        registeredCombos[slot] = (keyCode, modifiers)
        return true
    }

    /// Временно снимает Carbon-регистрацию на время записи хоткея в настройках,
    /// сохраняя `registeredCombos` для проверки конфликтов между слотами.
    func suspendAll() {
        lock.lock(); defer { lock.unlock() }
        for (slot, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
            hotKeyRefs[slot] = nil
        }
    }

    /// Восстанавливает Carbon-регистрацию для всех слотов после окончания записи.
    func resumeAll() {
        lock.lock(); defer { lock.unlock() }
        installEventHandlerIfNeeded()
        for (slot, combo) in registeredCombos where hotKeyRefs[slot] == nil {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                combo.keyCode,
                combo.modifiers,
                EventHotKeyID(signature: OSType(0x41425452), id: UInt32(slot.rawValue) + 1),
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs[slot] = ref
            }
        }
    }

    func unregister(slot: Slot) {
        lock.lock(); defer { lock.unlock() }
        unregisterLocked(slot: slot)
    }

    private func unregisterLocked(slot: Slot) {
        if let ref = hotKeyRefs[slot] {
            UnregisterEventHotKey(ref)
            hotKeyRefs[slot] = nil
        }
        registeredCombos[slot] = nil
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        // passUnretained — не ретайнит self, deinit снимет хендлер
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData else { return noErr }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                var hotKeyID = EventHotKeyID()
                guard
                    let event,
                    GetEventParameter(
                        event,
                        EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        &hotKeyID
                    ) == noErr
                else { return noErr }
                guard hotKeyID.signature == OSType(0x41425452),
                      let slot = Slot(rawValue: Int(hotKeyID.id) - 1)
                else { return OSStatus(eventNotHandledErr) }
                DispatchQueue.main.async {
                    manager.onKeyDown?(slot)
                }
                return noErr
            },
            1,
            &eventType,
            context,
            &eventHandler
        )
    }
}
