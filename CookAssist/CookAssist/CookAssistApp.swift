import SwiftUI

@main
struct CookAssistApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            Group {
                if state.onboardingComplete {
                    TabView(selection: $state.selectedTab) {
                        KitchenView()
                            .tabItem { Label("Kitchen", systemImage: "frying.pan") }.tag(0)
                        RecipeImportView()
                            .tabItem { Label("Recipe", systemImage: "book") }.tag(1)
                        ProfileView()
                            .tabItem { Label("Profile", systemImage: "person.wave.2") }.tag(2)
                    }
                    .tint(CookAssistTheme.accent)
                    .toolbarBackground(CookAssistTheme.surface, for: .tabBar)
                    .toolbarBackground(.visible, for: .tabBar)
                    .toolbarColorScheme(.dark, for: .tabBar)
                } else {
                    OnboardingView()
                }
            }
            .environmentObject(state)
            .preferredColorScheme(.dark)
        }
    }
}
