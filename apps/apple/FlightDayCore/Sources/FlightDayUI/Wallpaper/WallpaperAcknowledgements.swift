import SwiftUI
import FlightDayCore

struct WallpaperAcknowledgements: View {
    @State private var showing = false
    var body: some View {
        if WallpaperFeature.available {
            Button("Acknowledgements") { showing = true }
                .buttonStyle(OButtonStyle(padded: true))
                .accessibilityIdentifier("wallpaper-acknowledgements")
                .sheet(isPresented: $showing) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text("Acknowledgements").font(.title2)
                            Text(WallpaperAssets.starAcknowledgement)
                            Link("Creative Commons Attribution-ShareAlike 4.0", destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!)
                            Button("Done") { showing = false }
                        }.padding()
                    }
                }
        }
    }
}
