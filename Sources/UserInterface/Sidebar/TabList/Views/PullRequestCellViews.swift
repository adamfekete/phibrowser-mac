// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import Cocoa
import Combine
import SnapKit

/// Icon, title and hover background shared by the folder row and its rows.
class PullRequestBaseCellView: SidebarCellView {
    private static let iconSize: CGFloat = 16

    /// The pointer reached this row.
    var onHover: (() -> Void)?
    let iconView = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    private var iconLeading: Constraint?
    private var titleGap: Constraint?
    private(set) var isPointerInside = false

    var indentation: CGFloat { 0 }
    var titleWeight: NSFont.Weight { .regular }
    var titleTrailingInset: CGFloat { 8 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        addSubview(backgoundView)
        backgoundView.backgroundColor = .clear
        backgoundView.hoveredColor = NSColor(resource: .sidebarTabHovered)
        backgoundView.layer?.cornerRadius = 8
        backgoundView.selectedColor = NSColor(resource: .sidebarTabSelected)
        backgoundView.shadow = nil
        backgoundView.responseToClickAction = false
        backgoundView.hoverStateChanged = { [weak self] isHovered in
            self?.isPointerInside = isHovered
            self?.pointerInsideChanged()
            if isHovered { self?.onHover?() }
        }
        backgoundView.snp.makeConstraints {
            $0.leading.equalToSuperview().inset(WebContentConstant.edgesSpacing + indentation)
            $0.trailing.equalToSuperview().inset(WebContentConstant.edgesSpacing)
            $0.top.bottom.equalToSuperview().inset(2)
        }
        backgoundView.addSubview(iconView)
        backgoundView.addSubview(titleLabel)
        let metrics = Self.faviconColumnMetrics(iconSize: Self.iconSize)
        iconView.snp.makeConstraints {
            iconLeading = $0.leading.equalToSuperview().offset(metrics.leading).constraint
            $0.centerY.equalToSuperview()
            $0.width.height.equalTo(Self.iconSize)
        }
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.snp.makeConstraints {
            titleGap = $0.leading.equalTo(iconView.snp.trailing).offset(metrics.titleGap).constraint
            $0.trailing.lessThanOrEqualToSuperview().inset(titleTrailingInset)
            $0.centerY.equalToSuperview()
        }
        applyInterfaceTextSize()
        setAccessibilityElement(true)
        titleLabel.setAccessibilityElement(false)
        iconView.setAccessibilityElement(false)
    }

    func pointerInsideChanged() {}

    func setActive(_ isActive: Bool) {
        backgoundView.isSelected = isActive
        backgoundView.shadow = isActive ? selectedShadow : nil
    }

    override func applyInterfaceTextSize() {
        titleLabel.font = InterfaceTextSize.current.font(InterfaceTextSize.Base.Font.title, weight: titleWeight)
        let metrics = Self.faviconColumnMetrics(iconSize: Self.iconSize)
        iconLeading?.update(offset: metrics.leading)
        titleGap?.update(offset: metrics.titleGap)
    }

    func show(title: String, symbol: String?, color: ThemedColor, themeSource: ThemeSource) {
        titleLabel.stringValue = title
        setAccessibilityLabel(title)
        iconView.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        titleLabel.phi(source: themeSource).setTextColor(color)
        iconView.phi(source: themeSource)[\.contentTintColor] = color.nsColorMapper
    }
}

final class PullRequestFolderCellView: PullRequestBaseCellView {
    var browserState: BrowserState?
    var onToggle: (() -> Void)?
    private let chevron = SpaceRootChevronView()

    override var titleWeight: NSFont.Weight { .medium }
    override var titleTrailingInset: CGFloat { 28 }

    override func configure(with item: SidebarItem) {
        cancellables.removeAll()
        super.configure(with: item)
        guard let folder = item as? PullRequestFolderSidebarItem, let browserState else { return }
        if chevron.superview == nil {
            backgoundView.addSubview(chevron)
            chevron.setAccessibilityElement(false)
            chevron.snp.makeConstraints {
                $0.trailing.equalToSuperview().inset(8)
                $0.centerY.equalToSuperview()
                $0.width.equalTo(16)
                $0.height.equalTo(20)
            }
            setAccessibilityRole(.disclosureTriangle)
        }
        show(title: folder.title, symbol: "arrow.triangle.pull", color: .textMuted,
             themeSource: browserState.themeContext)
        chevron.phi(source: browserState.themeContext)[\.tintColor] = ThemedColor.textMuted.nsColorMapper
        chevron.setExpanded(folder.isExpanded, animated: false)
        setAccessibilityValue(folder.isExpanded ? 1 : 0)
        folder.$isActive
            .sink { [weak self] in self?.setActive($0) }
            .store(in: &cancellables)
        folder.$isExpanded
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] expanded in
                self?.chevron.setExpanded(
                    expanded, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                self?.setAccessibilityValue(expanded ? 1 : 0)
            }
            .store(in: &cancellables)
    }

    override func accessibilityPerformPress() -> Bool {
        onToggle?()
        return onToggle != nil
    }
}

final class PullRequestCellView: PullRequestBaseCellView {
    var browserState: BrowserState?
    private let closeButton = SideTabIconButton()

    override var indentation: CGFloat { 10 }
    /// Leaves room for the close button.
    override var titleTrailingInset: CGFloat { 28 }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupCloseButton()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupCloseButton()
    }

    private func setupCloseButton() {
        closeButton.image = NSImage(systemSymbolName: "minus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        closeButton.hoverFillColor = NSColor(resource: .sidebarTabHovered)
        let title = NSLocalizedString("sidebar.pullRequestFolder.closePageAction", value: "Close Page",
                                      comment: "Sidebar pull request folder - Tooltip of the minus button that closes a pull request's open page; its row stays")
        closeButton.toolTip = title
        closeButton.setAccessibilityLabel(title)
        closeButton.isHidden = true
        closeButton.onClick = { [weak self] in (self?.item as? PullRequestSidebarItem)?.closePage() }
        backgoundView.addSubview(closeButton)
        closeButton.snp.makeConstraints {
            $0.trailing.equalToSuperview().inset(4)
            $0.centerY.equalToSuperview()
            $0.width.height.equalTo(20)
        }
    }

    override func configure(with item: SidebarItem) {
        cancellables.removeAll()
        super.configure(with: item)
        if let row = item as? PullRequestSidebarItem {
            setAccessibilityRole(.button)
            row.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak row] _ in
                    guard let self, let row, self.item === row else { return }
                    self.show(row)
                }
                .store(in: &cancellables)
            show(row)
        } else if let row = item as? PullRequestFolderMessageItem {
            setAccessibilityRole(.button)
            row.$message
                .sink { [weak self] in self?.show(message: $0) }
                .store(in: &cancellables)
        }
    }

    override func pointerInsideChanged() {
        closeButton.isHidden = !isPointerInside || (item as? PullRequestSidebarItem)?.tab == nil
    }

    private func show(_ row: PullRequestSidebarItem) {
        guard let browserState else { return }
        let look = Self.look(of: row)
        show(title: row.title, symbol: look.symbol, color: look.color, themeSource: browserState.themeContext)
        toolTip = row.pullRequest.map { "\($0.title)\n\($0.repository)#\($0.number) · \($0.author)" } ?? row.title
        setActive(row.isActive)
        pointerInsideChanged()
    }

    private static func look(of row: PullRequestSidebarItem) -> (symbol: String, color: ThemedColor) {
        guard row.isListed, let pullRequest = row.pullRequest else { return ("arrow.triangle.pull", .textMuted) }
        switch pullRequest.standing {
        case .authored: return ("arrow.triangle.pull", pullRequest.isDraft ? .textMuted : .textPrimary)
        case .reviewRequested: return ("eye", .textPrimary)
        case .approved: return ("checkmark.circle", .approvedPullRequest)
        }
    }

    private func show(message: String) {
        guard let browserState else { return }
        show(title: message, symbol: nil, color: .textMuted, themeSource: browserState.themeContext)
        toolTip = message
        setActive(false)
        pointerInsideChanged()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let item else { return false }
        item.performAction(with: nil)
        return true
    }
}

private extension ThemedColor {
    static let approvedPullRequest = ThemedColor(lightHex: 0x1A7F37, darkHex: 0x3FB950)
}
