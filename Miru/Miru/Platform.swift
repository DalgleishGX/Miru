import SwiftUI
#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

extension Image {
    init(platformImage:PlatformImage) {
        #if os(macOS)
        self.init(nsImage:platformImage)
        #else
        self.init(uiImage:platformImage)
        #endif
    }
}

extension View {
    @ViewBuilder func backShortcut() -> some View {
        #if os(macOS)
        self.keyboardShortcut(.cancelAction)
        #else
        self
        #endif
    }
    @ViewBuilder func miruFocusSection() -> some View {
        self.focusSection()
    }
}

// tvOS already supplies the outer overscan-safe inset. Leave room inside it
// for focused artwork without scaling the entire interface.
enum Layout {
    #if os(tvOS)
    static let tv = true
    static let gutter:CGFloat = 32
    static let inset:CGFloat = 24
    static let controls:ControlSize = .regular
    static let posterColumns = Array(repeating:GridItem(.flexible(),spacing:gutter,alignment:.top),count:6)
    static let sheetWidth:CGFloat = 1120
    static let sheetHeight:CGFloat = 780
    #else
    static let tv = false
    static let gutter:CGFloat = 22
    static let inset:CGFloat = 12
    static let controls:ControlSize = .large
    static let posterColumns = [GridItem(.adaptive(minimum:174,maximum:245),spacing:24,alignment:.top)]
    static let sheetWidth:CGFloat = 680
    static let sheetHeight:CGFloat = 540
    #endif
}

#if os(tvOS)
// PlainButtonStyle still supplies a system focus plate on tvOS. Cards already
// draw their own focus on the artwork, so render only the label.
struct ArtworkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct TVActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ActionLabel(configuration:configuration)
    }

    private struct ActionLabel: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(.system(size:29,weight:.medium))
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(.horizontal,22)
                .frame(minWidth:74,minHeight:70)
                .background(focused ? Color.indigo : Color.white.opacity(0.10),in:Capsule())
                .contentShape(Capsule())
                .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
        }
    }
}
#endif

extension View {
    @ViewBuilder func miruActions() -> some View {
        #if os(tvOS)
        self.buttonStyle(TVActionStyle()).focusEffectDisabled()
        #else
        self
        #endif
    }
    @ViewBuilder func artworkButton() -> some View {
        #if os(tvOS)
        self.buttonStyle(ArtworkButtonStyle()).focusEffectDisabled()
        #else
        self.buttonStyle(.plain)
        #endif
    }
    @ViewBuilder func primaryAction() -> some View {
        #if os(tvOS)
        self.miruActions()
        #else
        self.buttonStyle(.borderedProminent)
        #endif
    }
}

struct DoneButton:View {
    let action:() -> Void
    @FocusState private var focused:Bool

    var body:some View {
        Button(action:action) {
            Text("Done")
                .font(Layout.tv ? .system(size:27,weight:.semibold) : .headline)
                .foregroundStyle(focused ? Color.black : Color.white)
                .padding(.horizontal,Layout.tv ? 24 : 14)
                .padding(.vertical,Layout.tv ? 13 : 7)
                .background(focused ? Color.white : Color.black.opacity(0.5),in:Capsule())
                .contentShape(Capsule())
        }
        .artworkButton()
        .focusEffectDisabled()
        .focused($focused)
        .backShortcut()
    }
}

extension Layout {
    static var sheetTitle:Font { tv ? .system(size:42,weight:.bold) : .title2.bold() }
    static var sheetHeading:Font { tv ? .system(size:28,weight:.semibold) : .headline }
}

extension View {
    func miruSheetFrame() -> some View {
        self.padding(.horizontal,Layout.tv ? 48 : 22)
            .padding(.vertical,Layout.tv ? 36 : 18)
            .frame(width:Layout.sheetWidth,height:Layout.sheetHeight,alignment:.topLeading)
    }

    func miruQRSheetFrame() -> some View {
        self.padding(Layout.tv ? 44 : 26)
            .frame(width:Layout.tv ? 680 : 420)
            #if os(tvOS)
            .presentationSizing(.fitted)
            #endif
    }
}

extension Layout {
    static let heroTop:CGFloat = tv ? 108 : 28
    static let heroGap:CGFloat = tv ? 44 : 28
    static let libraryColumns = 6
    static func libraryPosterWidth(_ usableWidth:CGFloat) -> CGFloat {
        let columns = tv ? libraryColumns : max(1,Int((usableWidth+gutter)/(174+gutter)))
        let width=(usableWidth-CGFloat(columns-1)*gutter)/CGFloat(columns)
        return tv ? max(60,width) : min(245,max(60,width))
    }
}

// The rows start on the text margin, but their scrolling viewport extends to
// the screen edge so offscreen cards stay mounted through the whole swipe.
extension EnvironmentValues {
    @Entry var seriesRowInset:CGFloat = Layout.inset
}
private struct SeriesRowViewport:ViewModifier {
    @Environment(\.seriesRowInset) private var inset
    func body(content:Content) -> some View {
        content
            .contentMargins(.horizontal,inset,for:.scrollContent)
            .scrollClipDisabled()
            .padding(.horizontal,-inset)
            .miruFocusSection()
    }
}
extension View {
    func seriesRowViewport() -> some View { modifier(SeriesRowViewport()) }
}
