import SwiftUI

@main
struct CookAssistApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            TabView(selection: $state.selectedTab) {
                SetupView()
                    .tabItem { Label("Prep", systemImage: "slider.horizontal.3") }.tag(0)
                RecipeImportView()
                    .tabItem { Label("Recipe", systemImage: "book") }.tag(1)
                KitchenView()
                    .tabItem { Label("Kitchen", systemImage: "frying.pan") }.tag(2)
                ProfileView()
                    .tabItem { Label("Profile", systemImage: "person.wave.2") }.tag(3)
            }
            .environmentObject(state)
        }
    }
}
