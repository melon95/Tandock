import SwiftUI

// MARK: - Tandock UI Primitives (shadcn-style owned SwiftUI components)
//
// 统一沉淀高频原子控件，避免各视图手写 Menu / Toggle / Button 样式导致的
// 双箭头、accent 误染色、圆角/高度不统一与悬停反馈缺失。

enum TandockControlSize {
    case mini
    case small
    case regular

    var height: CGFloat {
        switch self {
        case .mini: 22
        case .small: 24
        case .regular: 28
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .mini: 6
        case .small: 8
        case .regular: 10
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .mini: 10.5
        case .small: 11.5
        case .regular: 12.5
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .mini: 10
        case .small: 11.5
        case .regular: 13
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .mini: TandockMetrics.radiusChip
        case .small, .regular: TandockMetrics.cornerRadius
        }
    }
}

enum TandockTone {
    case neutral
    case accent
    case success
    case warning
    case danger

    var foreground: Color {
        switch self {
        case .neutral: .secondary
        case .accent: Color.tandockAccent
        case .success: Color.tandockOK
        case .warning: Color.tandockWarn
        case .danger: Color.tandockErr
        }
    }

    var tintBackground: Color {
        switch self {
        case .neutral: Color.primary.opacity(0.05)
        case .accent: Color.tandockAccent.opacity(0.13)
        case .success: Color.tandockOK.opacity(0.13)
        case .warning: Color.tandockWarn.opacity(0.14)
        case .danger: Color.tandockErr.opacity(0.13)
        }
    }

    var border: Color {
        switch self {
        case .neutral: Color.tandockHairline
        case .accent: Color.tandockAccent.opacity(0.45)
        case .success: Color.tandockOK.opacity(0.45)
        case .warning: Color.tandockWarn.opacity(0.50)
        case .danger: Color.tandockErr.opacity(0.45)
        }
    }
}

enum TandockButtonVariant {
    case ghost
    case subtle
    case outline
    case primary
    case success
    case destructive
}

// MARK: - 1. TandockIconButton

struct TandockIconButton: View {
    let systemImage: String
    var variant: TandockButtonVariant = .outline
    var size: TandockControlSize = .small
    var disabled: Bool = false
    let help: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size.iconSize, weight: iconWeight))
                .foregroundStyle(foregroundColor)
                .frame(width: size.height + 2, height: size.height)
                .background(
                    backgroundColor,
                    in: RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                )
                .overlay {
                    if let strokeColor {
                        RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                            .strokeBorder(strokeColor)
                    }
                }
                .animation(TandockMotion.hover, value: hovering)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering = $0 }
        .help(help)
    }

    private var iconWeight: Font.Weight {
        switch variant {
        case .primary, .success, .destructive: .semibold
        default: .medium
        }
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary, .success, .destructive: .white
        case .ghost, .subtle, .outline: hovering ? .primary : .secondary
        }
    }

    private var backgroundColor: Color {
        switch variant {
        case .ghost:
            return hovering ? Color.primary.opacity(0.07) : .clear
        case .subtle:
            return Color.primary.opacity(hovering ? 0.09 : 0.05)
        case .outline:
            return hovering
                ? Color.primary.opacity(0.05)
                : Color(nsColor: .windowBackgroundColor)
        case .primary:
            return Color.tandockAccent.opacity(hovering ? 0.90 : 1)
        case .success:
            return Color.tandockOK.opacity(hovering ? 0.90 : 1)
        case .destructive:
            return Color.tandockErr.opacity(hovering ? 0.90 : 1)
        }
    }

    private var strokeColor: Color? {
        switch variant {
        case .outline:
            return hovering ? Color.primary.opacity(0.18) : Color.tandockHairline
        default:
            return nil
        }
    }
}

// MARK: - 2. TandockIconToggle

struct TandockIconToggle: View {
    let systemImage: String
    var activeSystemImage: String? = nil
    let isOn: Bool
    var tone: TandockTone = .accent
    var size: TandockControlSize = .small
    var showBorder: Bool = true
    let help: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? (activeSystemImage ?? systemImage) : systemImage)
                .font(.system(size: size.iconSize, weight: .medium))
                .foregroundStyle(isOn ? tone.foreground : (hovering ? Color.primary : Color.secondary))
                .frame(width: size.height + 2, height: size.height)
                .background(
                    backgroundColor,
                    in: RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                )
                .overlay {
                    if showBorder {
                        RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                            .strokeBorder(borderColor)
                    }
                }
                .animation(TandockMotion.hover, value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }

    private var backgroundColor: Color {
        if isOn { return tone.tintBackground }
        if showBorder {
            return hovering ? Color.primary.opacity(0.05) : Color(nsColor: .windowBackgroundColor)
        }
        return Color.primary.opacity(hovering ? 0.08 : 0.04)
    }

    private var borderColor: Color {
        if isOn { return tone.border }
        return hovering ? Color.primary.opacity(0.18) : Color.tandockHairline
    }
}

// MARK: - 3. TandockActionButton

struct TandockActionButton: View {
    let title: String?
    var systemImage: String? = nil
    var variant: TandockButtonVariant = .primary
    var size: TandockControlSize = .small
    var disabled: Bool = false
    var help: String? = nil
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: size.iconSize - 1, weight: .semibold))
                }
                if let title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: size.fontSize, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, title == nil ? size.horizontalPadding : size.horizontalPadding + 2)
            .frame(height: size.height)
            .background(
                backgroundColor,
                in: RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
            )
            .overlay {
                if variant == .outline {
                    RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                        .strokeBorder(hovering ? Color.primary.opacity(0.18) : Color.tandockHairline)
                }
            }
            .animation(TandockMotion.hover, value: hovering)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovering = $0 }
        .help(help ?? "")
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary, .success, .destructive: .white
        case .ghost, .subtle, .outline: .primary
        }
    }

    private var backgroundColor: Color {
        switch variant {
        case .ghost: hovering ? Color.primary.opacity(0.07) : .clear
        case .subtle: Color.primary.opacity(hovering ? 0.09 : 0.05)
        case .outline: hovering ? Color.primary.opacity(0.05) : Color(nsColor: .windowBackgroundColor)
        case .primary: Color.tandockAccent.opacity(hovering ? 0.90 : 1)
        case .success: Color.tandockOK.opacity(hovering ? 0.90 : 1)
        case .destructive: Color.tandockErr.opacity(hovering ? 0.90 : 1)
        }
    }
}

// MARK: - 4. TandockMenuPill

/// 统一胶囊式下拉菜单：强制隐藏系统多余指示器、使用中性配色与单一细下拉箭头，
/// 彻底避免 `.menuStyle(.borderlessButton)` 导致的双箭头与 accent 误染色。
struct TandockMenuPill<Content: View>: View {
    let title: String
    var systemImage: String? = nil
    var size: TandockControlSize = .small
    var disabled: Bool = false
    var help: String = ""
    @ViewBuilder let menuContent: () -> Content

    @State private var hovering = false

    var body: some View {
        Menu {
            menuContent()
        } label: {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: size.iconSize - 0.5))
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.system(size: size.fontSize, weight: .medium))
                    .foregroundStyle(disabled ? .tertiary : .primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, size.horizontalPadding)
            .frame(height: size.height)
            .background(
                hovering ? Color.primary.opacity(0.04) : Color(nsColor: .windowBackgroundColor),
                in: RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
                    .strokeBorder(hovering ? Color.primary.opacity(0.18) : Color.tandockHairline)
            }
            .animation(TandockMotion.hover, value: hovering)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .onHover { hovering = $0 }
        .help(help)
    }
}

// MARK: - 5. TandockBadge

struct TandockBadge: View {
    let text: String
    var systemImage: String? = nil
    var dotColor: Color? = nil
    var tone: TandockTone = .neutral
    var monospaced: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5, weight: .medium))
            }
            Text(text)
                .font(.system(size: 10.5, weight: .medium, design: monospaced ? .monospaced : .default))
                .lineLimit(1)
        }
        .foregroundStyle(tone == .neutral ? Color.secondary : tone.foreground)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(
            tone.tintBackground,
            in: Capsule()
        )
    }
}
