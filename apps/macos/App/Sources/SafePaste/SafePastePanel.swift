import AppUIKit
import AppKit
import Combine
import DetectionCore
import OffsendRustBridge
import HotkeyService
import RiskScoringCore
import SwiftUI

@MainActor
final class SafePastePanelController: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private var passivePanel: NSPanel?
    private var outsideClickMonitors = Set<AnyCancellable>()
    private let events = PassthroughSubject<SafePasteKey, Never>()
    private let interactive: Bool
    private var pendingAction: SafePastePopupAction?
    private var onClose: ((SafePastePanelController, SafePastePopupAction?) -> Void)?
    private var keyMonitor: AnyCancellable?

    init(
        originalText: String,
        entities: [SensitiveEntity],
        assessment: RiskAssessment,
        wasTruncated: Bool,
        interactive: Bool,
        onClose: @escaping (SafePastePanelController, SafePastePopupAction?) -> Void
    ) {
        self.onClose = onClose
        self.interactive = interactive
        super.init()
        let rootView = SafePastePopupView(
            originalText: originalText,
            entities: entities,
            assessment: assessment,
            wasTruncated: wasTruncated,
            interactive: interactive,
            events: events,
            close: { [weak self] action in
                guard let self, self.pendingAction == nil else { return }
                self.pendingAction = action
                self.dismiss()
            }
        )
        let host = NSHostingController(rootView: rootView)
        if interactive {
            popover.behavior = .transient
            popover.animates = false
            popover.contentSize = NSSize(width: 380, height: 500)
            popover.contentViewController = host
            popover.delegate = self
        } else {
            // Even without NSApp.activate(), an NSPopover can become key over another app.
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.becomesKeyOnlyIfNeeded = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.level = .statusBar
            panel.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.contentViewController = host
            passivePanel = panel
        }
    }

    var hasKeyboardFocus: Bool {
        interactive && popover.isShown && popover.contentViewController?.view.window?.isKeyWindow == true
    }

    func requestDirectPaste() {
        events.send(.direct)
    }

    func popoverDidShow(_ notification: Notification) {
        guard interactive, let view = popover.contentViewController?.view, let window = view.window else { return }
        window.makeKey()
        window.makeFirstResponder(view)
        // Scope shortcuts to this exact window. Tab also works with macOS Keyboard Navigation off.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self, weak window] event in
            guard let self, let window, event.window === window, window.isKeyWindow,
                  let key = SafePasteKey(event: event) else { return event }
            if !event.isARepeat || key == .next || key == .previous { self.events.send(key) }
            return nil
        }) {
            keyMonitor = AnyCancellable { NSEvent.removeMonitor(monitor) }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        keyMonitor = nil
        finish()
    }

    private func finish() {
        onClose?(self, pendingAction)
        onClose = nil
    }

    func show(from statusItem: NSStatusItem) {
        guard let button = statusItem.button, let anchor = button.window else {
            finish()
            return
        }
        if let passivePanel {
            showWarning(passivePanel, below: anchor)
            return
        }
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }

    private func showWarning(_ panel: NSPanel, below anchor: NSWindow) {
        guard let view = panel.contentView else { return }
        let visible = anchor.screen?.visibleFrame ?? anchor.frame
        panel.setContentSize(view.fittingSize)
        let x = min(anchor.frame.midX - panel.frame.width / 2, visible.maxX - panel.frame.width - 8)
        panel.setFrameTopLeftPoint(NSPoint(x: max(x, visible.minX + 8), y: anchor.frame.minY - 5))
        panel.orderFrontRegardless()

        // Match transient popover dismissal without listening for other apps' keystrokes.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.close()
        }) {
            AnyCancellable { NSEvent.removeMonitor(monitor) }.store(in: &outsideClickMonitors)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self, weak panel] event in
            if event.window !== panel { self?.close() }
            return event
        }) {
            AnyCancellable { NSEvent.removeMonitor(monitor) }.store(in: &outsideClickMonitors)
        }
    }

    private func dismiss() {
        if let passivePanel {
            outsideClickMonitors.removeAll()
            passivePanel.orderOut(nil)
            finish()
        } else {
            popover.performClose(nil)
        }
    }

    func close() {
        pendingAction = nil
        dismiss()
    }
}

enum SafePastePopupAction {
    case maskAndPaste([SensitiveEntity])
    case copySafeVersion([SensitiveEntity])
    case pasteOriginal
    case cancel
}

private struct SafePastePopupView: View {
    let originalText: String
    let entities: [SensitiveEntity]
    let assessment: RiskAssessment
    let wasTruncated: Bool
    let events: PassthroughSubject<SafePasteKey, Never>
    let close: (SafePastePopupAction) -> Void

    @State private var safePasteHotkey = HotkeyDisplay.safePaste
    @State private var maskedTypes: Set<SensitiveEntityType>
    @State private var expandedTypes = Set<SensitiveEntityType>()
    @State private var focus: SafePasteControl?
    @FocusState private var buttonFocus: SafePasteControl?

    init(
        originalText: String,
        entities: [SensitiveEntity],
        assessment: RiskAssessment,
        wasTruncated: Bool,
        interactive: Bool,
        events: PassthroughSubject<SafePasteKey, Never>,
        close: @escaping (SafePastePopupAction) -> Void
    ) {
        self.originalText = originalText
        self.entities = entities
        self.assessment = assessment
        self.wasTruncated = wasTruncated
        self.events = events
        self.close = close
        _focus = State(initialValue: interactive ? .primary : nil)
        _maskedTypes = State(initialValue: Set(entities.map(\.type)))
    }

    private var counts: [(SensitiveEntityType, Int)] {
        Dictionary(grouping: entities, by: \.type)
            .map { ($0.key, $0.value.count) }
            .sorted { $0.0.rawValue < $1.0.rawValue }
    }

    var body: some View {
        OFPanel(width: 380) {
            VStack(spacing: 0) {
                headerSection
                OFDivider()
                bodySection
                actionsSection
                OFDivider()
                OFPrivacyFooter(hotkey: safePasteHotkey.isEmpty ? nil : safePasteHotkey)
            }
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            safePasteHotkey = HotkeyDisplay.safePaste
            if let focus { buttonFocus = focus }
        }
        .onReceive(events, perform: handleKey)
        .onReceive(NotificationCenter.default.publisher(for: .keyboardShortcutDidChange)) { _ in
            safePasteHotkey = HotkeyDisplay.safePaste
        }
        .animation(.easeInOut(duration: 0.2), value: assessment.score)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(uiRisk.dimColor)
                        .frame(width: 40, height: 40)

                    riskIcon
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.ofText)

                        OFRiskBadge(risk: uiRisk)
                    }

                    Text(recommendation)
                        .font(.system(size: 12))
                        .foregroundColor(.ofTextSub)
                }

                Spacer()
            }

            OFRiskMeterBar(risk: uiRisk, score: min(assessment.score, 100))
        }
        .padding(OFSpacing.xl)
        .background(
            LinearGradient(
                colors: [uiRisk.dimColor, Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private var bodySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if wasTruncated {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.ofAmber)

                    Text(OffsendStrings.safePasteWarningTruncated)
                        .font(.system(size: 11))
                        .foregroundColor(.ofAmberText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, OFSpacing.xl)
                .padding(.top, OFSpacing.md)
            }

            if assessment.hasCriticalSecret {
                criticalBody
            } else {
                mediumBody
            }
        }
    }

    private var mediumBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            entityList
                .padding(OFSpacing.xl)

            OFDivider()

            maskedPreviewCard
                .padding(OFSpacing.xl)
        }
    }

    private var criticalBody: some View {
        VStack(alignment: .leading, spacing: OFSpacing.md) {

            entityList

            maskedPreviewCard
        }
        .padding(OFSpacing.xl)
    }

    private var maskedPreviewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(OffsendStrings.safePasteSectionMaskedPreview)

            ScrollView(.vertical) {
                Text(maskedPreview)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.ofTextSub)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
            }
            .frame(maxWidth: .infinity, minHeight: 72, maxHeight: 105, alignment: .topLeading)
            .background(Color.ofBg2)
            .cornerRadius(OFRadius.sm)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var entityList: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle(OffsendStrings.safePasteSectionDetectedEntities)
                .padding(.bottom, 6)

            ForEach(counts, id: \.0) { type, count in
                OFCategoryRow(
                    entity: OFDetectedEntity(
                        icon: type.isSecret ? "key.fill" : icon(for: type),
                        label: displayName(type, count: count),
                        count: count,
                        severity: severity(for: type),
                        values: previewValues(for: type)
                    ),
                    isOn: binding(for: type),
                    isExpanded: expansion(for: type),
                    highlightDisclosure: focus == .disclosure(type),
                    highlightToggle: focus == .category(type)
                )
            }
        }
    }

    private var actionsSection: some View {
        VStack(spacing: 8) {
            OFButton(
                title: primaryActionTitle,
                variant: .primary,
                icon: primaryActionIcon,
                fillsWidth: true,
                disabled: maskedTypes.isEmpty,
                action: confirm
            )
            .focused($buttonFocus, equals: .primary)
            .overlay(focusRing(.primary))
            .keyboardShortcut(.defaultAction)

            HStack(spacing: 8) {
                OFButton(title: OffsendStrings.safePasteActionCancel, variant: .ghost, fillsWidth: true) {
                    close(.cancel)
                }
                .focused($buttonFocus, equals: .cancel)
                .overlay(focusRing(.cancel))
                .keyboardShortcut(.cancelAction)

                if !assessment.hasCriticalSecret {
                    OFButton(title: OffsendStrings.safePasteActionPasteOriginal, variant: .outline, fillsWidth: true) {
                        close(.pasteOriginal)
                    }
                    .focused($buttonFocus, equals: .original)
                    .overlay(focusRing(.original))
                    .keyboardShortcut(.return, modifiers: .option)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, OFSpacing.xl)
        .padding(.vertical, OFSpacing.md)
    }

    private var riskIcon: some View {
        Image(systemName: assessment.hasCriticalSecret ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
            .font(.system(size: 20))
            .foregroundColor(uiRisk.accentColor)
    }

    private var uiRisk: OFRiskLevel {
        assessment.hasCriticalSecret ? .critical : .medium
    }

    private var title: String {
        assessment.hasCriticalSecret ? OffsendStrings.safePasteTitleCriticalSecret : OffsendStrings.safePasteTitleSensitiveData
    }

    private var recommendation: String {
        if assessment.hasCriticalSecret {
            return OffsendStrings.safePasteRecommendationCritical
        }
        return OffsendStrings.safePasteRecommendationMask
    }

    private func binding(for type: SensitiveEntityType) -> Binding<Bool> {
        Binding(
            get: { maskedTypes.contains(type) },
            set: { isOn in
                if isOn {
                    maskedTypes.insert(type)
                } else {
                    maskedTypes.remove(type)
                }
            }
        )
    }

    private var enabledEntities: [SensitiveEntity] {
        entities.filter { maskedTypes.contains($0.type) }
    }

    private var maskedPreview: String {
        guard !maskedTypes.isEmpty else { return originalText }
        return (try? RustMaskingEngine().maskForPaste(
            text: originalText, entities: enabledEntities, ttl: .neverStore
        ).maskedText) ?? OffsendStrings.statusSafePasteMaskFailed
    }

    private func confirm() {
        guard !maskedTypes.isEmpty else { return }
        close(assessment.hasCriticalSecret ? .copySafeVersion(enabledEntities) : .maskAndPaste(enabledEntities))
    }

    private func expansion(for type: SensitiveEntityType) -> Binding<Bool> {
        Binding(get: { expandedTypes.contains(type) }, set: { expanded in
            if expanded { expandedTypes.insert(type) } else { expandedTypes.remove(type) }
        })
    }

    @ViewBuilder private func focusRing(_ control: SafePasteControl) -> some View {
        if focus == control {
            RoundedRectangle(cornerRadius: OFRadius.sm)
                .stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                .allowsHitTesting(false)
        }
    }

    private func handleKey(_ key: SafePasteKey) {
        switch key {
        case .next, .previous:
            let controls = SafePasteControl.controls(counts: counts, critical: assessment.hasCriticalSecret)
            focus = (focus ?? .primary).moved(in: controls, backwards: key == .previous)
            buttonFocus = focus
        case .primary:
            confirm()
        case .cancel:
            close(.cancel)
        case .original:
            if !assessment.hasCriticalSecret { close(.pasteOriginal) }
        case .direct:
            if !assessment.hasCriticalSecret && !wasTruncated { close(.maskAndPaste(entities)) }
        case .activate:
            switch focus {
            case .primary: confirm()
            case .original: handleKey(.original)
            case .cancel: close(.cancel)
            case .category(let type): binding(for: type).wrappedValue.toggle()
            case .disclosure(let type): expansion(for: type).wrappedValue.toggle()
            case nil: break
            }
        }
    }

    private var allTypesMasked: Bool {
        maskedTypes == Set(entities.map(\.type))
    }

    private var primaryActionTitle: String {
        if assessment.hasCriticalSecret {
            return allTypesMasked ? OffsendStrings.safePasteActionCopySafeVersion : OffsendStrings.safePasteActionCopyEditedVersion
        }
        return OffsendStrings.safePasteActionMaskAndPaste
    }

    private var primaryActionIcon: String {
        if assessment.hasCriticalSecret {
            return allTypesMasked ? "shield.fill" : "square.and.pencil"
        }
        return "shield.lefthalf.filled"
    }

    private func previewValues(for type: SensitiveEntityType) -> [String] {
        entities
            .filter { $0.type == type }
            .map { previewValue(for: $0) }
    }

    private func previewValue(for entity: SensitiveEntity) -> String {
        guard entity.type.isSecret else {
            return entity.value
        }

        let value = entity.value
        guard value.count > 8 else {
            return String(repeating: "•", count: max(value.count, 4))
        }

        return "\(value.prefix(4))••••\(value.suffix(4))"
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .kerning(0.8)
            .foregroundColor(.ofTextMuted)
    }

    private func displayName(_ type: SensitiveEntityType, count: Int) -> String {
        AppLocalization.sensitiveEntityTypeName(type, plural: count != 1)
    }

    private func icon(for type: SensitiveEntityType) -> String {
        switch type {
        case .email:
            return "envelope"
        case .phone:
            return "phone"
        case .money:
            return "dollarsign"
        case .url:
            return "link"
        case .ipAddress, .internalDomain, .customInternalDomain:
            return "network"
        case .contractId, .invoiceId, .orderId:
            return "doc.text"
        case .customClient, .customCompany, .customProject:
            return "building.2"
        default:
            return type.isSecret ? "key.fill" : "tag.fill"
        }
    }

    private func severity(for type: SensitiveEntityType) -> OFEntitySeverity {
        if type.isSecret {
            return .critical
        }

        switch type {
        case .creditCardLike, .iban:
            return .high
        case .email, .phone, .money, .url, .ipAddress:
            return .medium
        default:
            return .medium
        }
    }
}
