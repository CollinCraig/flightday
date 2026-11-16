import SwiftUI
import FlightDayCore

/// The official unmodified mark covers general Apple forecasts and even a dry Apple nowcast.
public struct RainAttribution: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    // Decode the exact bundled PNG, bypassing platform named-image/template rendering.
    private static let mark: DecodedImage? = {
        guard let url = Bundle.module.url(forResource: "apple-weather-light", withExtension: "png"),
              let data = try? Data(contentsOf: url) else { return nil }
        return ImageLoader.decode(data, maxPixel: 231)
    }()
    public init() {}
    public var body: some View {
        if model.isDemo { Text("Sample data").ofont(.eyebrow) }
        else if let url = model.appleWeatherAttribution {
            VStack(alignment: .leading, spacing: 4) {
                Button { openURL(url) } label: {
                    HStack(spacing: 8) {
                        Text(model.appleWeatherAttributionLabel).ofont(.eyebrow)
                        if let mark = Self.mark {
                        Image(decorative: mark.cg, scale: 1).renderingMode(.original).resizable().scaledToFit().frame(width: 110, height: 25)
                            .padding(4).background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }.padding(.vertical, 4)
                }.buttonStyle(OButtonStyle()).accessibilityLabel("Apple Weather attribution")
                #if os(tvOS)
                Text(url.absoluteString).ofont(.eyebrow)
                #endif
            }
        }
        if !model.isDemo, model.rainHint != nil, model.rainNowcast?.source.hasPrefix("Open-Meteo") == true {
            Text("Open-Meteo").ofont(.eyebrow)
        }
    }
}
