import SwiftUI

@main
struct ReceiverApp: App {
    @StateObject private var vm = ScannerViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(vm: vm)
                .onAppear { vm.requestAndStart() }
        }
    }
}
