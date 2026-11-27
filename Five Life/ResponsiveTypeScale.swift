import SwiftUI

private struct ResponsiveTypeScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1.0
}

extension EnvironmentValues {
    var responsiveTypeScale: CGFloat {
        get { self[ResponsiveTypeScaleKey.self] }
        set { self[ResponsiveTypeScaleKey.self] = newValue }
    }
}

enum ResponsiveTypeScale {
    static let tabletMinimumWidth: CGFloat = 700

    static func scale(for width: CGFloat, horizontalSizeClass: UserInterfaceSizeClass? = nil,
                      verticalSizeClass: UserInterfaceSizeClass? = nil) -> CGFloat {
        if isTabletLayout(width: width, horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass) {
            return 1.30
        }

        let referenceWidth: CGFloat = 393
        let rawScale = max(0, width) / referenceWidth
        return min(max(rawScale, 0.9), verticalSizeClass == .compact ? 1.1 : 1.25)
    }

    static func isTabletLayout(width: CGFloat, horizontalSizeClass: UserInterfaceSizeClass? = nil,
                               verticalSizeClass: UserInterfaceSizeClass? = nil) -> Bool {
        width >= tabletMinimumWidth && horizontalSizeClass != .compact && verticalSizeClass != .compact
    }

    static func horizontalContentPadding(for width: CGFloat, horizontalSizeClass: UserInterfaceSizeClass? = nil,
                                         verticalSizeClass: UserInterfaceSizeClass? = nil) -> CGFloat {
        let base: CGFloat = isTabletLayout(width: width, horizontalSizeClass: horizontalSizeClass,
                                           verticalSizeClass: verticalSizeClass) ? min(max(width * 0.07, 48), 88) : 16
        // Keep journal lines readable in an unfolded window and on large iPads.
        return max(base, (width - 760) / 2)
    }

    static func cardContentPadding(for scale: CGFloat) -> CGFloat {
        scale >= 1.30 ? 22 : 14 * scale
    }
}
