import SwiftUI

struct ContentView: View {
    @ObservedObject var viewModel: WebViewModel

    var body: some View {
        TasksWebView(viewModel: viewModel)
            .ignoresSafeArea()
    }
}
