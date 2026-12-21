import SwiftUI
import FlickrKit

struct TVRootView: View {
    @EnvironmentObject private var session: FlickrSession
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var showSlideshow = false
    @State private var didAutoStart = false

    var body: some View {
        TabView {
            TVHomeView(showSlideshow: $showSlideshow)
                .tabItem { Text("Play") }

            TVSettingsView()
                .tabItem { Text("Settings") }

            TVAuthView()
                .tabItem { Text("Account") }
        }
        .fullScreenCover(isPresented: $showSlideshow) {
            TVSlideshowView()
                .environmentObject(session)
                .environmentObject(settingsStore)
        }
        .onAppear {
            guard !didAutoStart else { return }
            guard session.isSignedIn || settingsStore.settings.testMode else { return }
            didAutoStart = true
            showSlideshow = true
        }
    }
}

struct TVHomeView: View {
    @EnvironmentObject private var session: FlickrSession
    @EnvironmentObject private var settingsStore: SettingsStore
    @Binding var showSlideshow: Bool

    var body: some View {
        VStack(spacing: 24) {
            Text("FLICKR")
                .font(.largeTitle.bold())
            Text("Photostream & album slideshow")
                .foregroundStyle(.secondary)

            Button("Start Slideshow") {
                showSlideshow = true
            }
            .disabled(!session.isSignedIn && !settingsStore.settings.testMode)
        }
    }
}
